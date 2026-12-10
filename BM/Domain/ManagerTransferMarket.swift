import Foundation

enum ManagerTransferRole: String, Codable, CaseIterable {
    case regular = "주전 우선", rotation = "로테이션", development = "육성"
    case starter = "선발 로테이션", bullpen = "불펜 중심", competition = "경쟁"

    static func choices(for player: ManagerWorldPlayer) -> [Self] {
        player.role == .pitcher ? [.starter, .bullpen, .competition] : [.regular, .rotation, .development]
    }
}

struct ManagerTransferTerms: Codable, Equatable {
    let playerID: UUID
    let buyerID: String
    let sellerID: String
    let fee: Int
    let weekly: Int
    let role: ManagerTransferRole
    var buyerReserveID: UUID?
    var guaranteeThroughYear: Int? = nil
}

struct ManagerCarriedPlayerContract: Codable, Equatable {
    let dealID: UUID
    let terms: ManagerTransferTerms
}

enum ManagerTransferAction: Codable, Equatable {
    case offer(ManagerTransferTerms)
    case confirm(UUID, reserve: UUID?)
    case accept(ManagerTransferTerms)
    case withdraw(UUID)
    case reject(UUID)
    case register(UUID, replacing: UUID?)
}

struct ManagerTransferCommand: Codable, Equatable, Identifiable {
    let id: UUID
    let revision: Int
    let date: String
    let action: ManagerTransferAction
}

struct ManagerTransferRegistration: Codable, Equatable {
    let playerID: UUID
    let teamID: String
    let number: Int
    let active: Bool
}

struct ManagerTransferReceipt: Codable, Equatable, Identifiable {
    let command: ManagerTransferCommand
    let deal: ManagerTransferTerms?
    let registrations: [ManagerTransferRegistration]
    var id: UUID { command.id }
    var resultRevision: Int { command.revision + 1 }
}

struct ManagerTransferMarket: Codable, Equatable {
    var version = 1
    var receipts: [ManagerTransferReceipt] = []
    var deals: [ManagerTransferReceipt] { receipts.filter { $0.deal != nil } }
    func rosterChanges(through revision: Int = .max) -> [UUID: ManagerTransferRegistration] {
        receipts.lazy.filter { $0.resultRevision <= revision }.flatMap(\.registrations).reduce(into: [:]) {
            $0[$1.playerID] = $1
        }
    }
    func registrationChanged(through revision: Int) -> Bool {
        receipts.contains { $0.resultRevision <= revision && !$0.registrations.isEmpty }
    }
}

/// Japan's transaction calendar and club treasuries belong to this manager career.
struct ManagerJapanMarket: Codable, Equatable {
    static let leagueID = "npb-first-team"
    static let teamIDs = CareerTeamDirectory.japaneseFirstIDs
    static let openingFunds = 3_000_000_000
    static let payrollLimit = 2_400_000_000
    let year: Int
    let opensOn: String
    let closesOn: String
    let openingCash: [String: Int]

    static func make(year: Int, cash: [String: Int]? = nil) -> Self {
        .init(year: year, opensOn: "\(year)-06-25", closesOn: "\(year)-07-05",
              openingCash: cash ?? Dictionary(uniqueKeysWithValues: teamIDs.map { ($0, openingFunds) }))
    }

    static func isJapanese(_ team: String) -> Bool { teamIDs.contains(team) }

    @MainActor static func schedule(year: Int) throws -> [SeasonFixture] {
        try SeasonSchedule.fixtures(year: year, schoolIDs: teamIDs)
    }

    @MainActor static func isOpen(in world: ManagerWorld, on date: String) -> Bool {
        // Before the first commitment, use the same approved policy as the saved calendar, without adopting it on read.
        let market = world.japanMarket ?? make(year: world.seasonYear)
        return market.year == world.seasonYear && market.opensOn <= date && date <= market.closesOn
    }

    @MainActor static func seedPlayer(seed: UInt64, team: String, number: Int) -> ManagerWorldPlayer? {
        guard let teamIndex = teamIDs.firstIndex(of: team), (1...26).contains(number) else { return nil }
        let path = "manager-japan-player-v1/\(seed)/\(team)/\(number)"
        let positions = ["C", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF", "1B", "2B", "3B", "LF", "RF"]
        let last = ["사토", "스즈키", "다카하시", "다나카", "이토", "와타나베", "야마모토", "나카무라", "고바야시",
                    "사이토", "가토", "요시다", "야마다", "사사키", "야마구치", "마쓰모토", "이노우에",
                    "기무라", "하야시", "시미즈", "야마자키", "아베", "모리", "이케다", "하라", "오카다"]
        let first = ["렌", "하루", "진", "준", "켄", "쇼", "유", "소라", "료", "다쿠", "신", "레이",
                     "코타", "다이", "카이", "마코토", "리쿠", "겐", "유토", "다이치", "아키라", "유마",
                     "미나토", "료타", "나오", "슈"]
        func value(_ tag: String) -> Double {
            Double(46 + ManagerWorldGeneration.key(path + "/" + tag) % 29)
        }
        let birthYear = 2006 - Int(ManagerWorldGeneration.key(path + "/age") % 15)
        let name = last[number-1] + " " + first[(number-1+teamIndex*4) % first.count]
        return ManagerWorldPlayer(id: ManagerWorldGeneration.identity(path), name: name, birthDate: "\(birthYear)-01-01",
            number: number, teamID: team, role: number <= 12 ? .pitcher : .batter,
            position: number <= 12 ? "P" : positions[number-13],
            abilities: .init(contact: value("contact"), power: value("power"), discipline: value("discipline"),
                speed: value("speed"), defense: value("defense"), arm: value("arm"), mental: value("mental"),
                velocity: value("velocity"), control: value("control"), stuff: value("stuff"),
                breaking: value("breaking"), stamina: value("stamina")), fatigue: 0)
    }

    @MainActor static func roster(_ team: String, in world: ManagerWorld, through revision: Int = .max) -> [ManagerWorldPlayer] {
        let opening = world.seasonRollover?.openingRegistration ?? []
        let removed = Set(opening.map(\.playerID)).union(world.market?.rosterChanges(through: revision).keys.map { $0 } ?? [])
        return (1...26).compactMap { seedPlayer(seed: world.seed, team: team, number: $0) }.filter { !removed.contains($0.id) }
    }

    @MainActor static func salary(for player: ManagerWorldPlayer) -> Int {
        let skill = player.role == .pitcher ? player.abilities.control : player.abilities.contact
        return (25 + Int(skill)) * 1_000_000
    }

    @MainActor func validate(in world: ManagerWorld) throws {
        let expected = Self.make(year: world.seasonYear, cash: openingCash)
        guard self == expected, Set(openingCash.keys) == Set(Self.teamIDs),
              openingCash.values.allSatisfy({ (0...(Int.max / 4)).contains($0) }),
              let schedule = try? Self.schedule(year: year), schedule.count == 90 else { throw ManagerTransferError.invalid }
        let isCarry = world.seasonRollover?.openingJapanMarket == self
        guard isCarry || (openingCash.values.allSatisfy({ $0 == Self.openingFunds })
              && world.market?.receipts.contains(where: {
                  if case let .offer(terms) = $0.command.action { return Self.isJapanese(terms.sellerID) }
                  return false
              }) == true) else { throw ManagerTransferError.invalid }
    }
}

extension ManagerWorld {
    var domesticStartingPlayers: [ManagerWorldPlayer] { japanMarket == nil ? players : players.filter { !ManagerJapanMarket.isJapanese($0.teamID) } }
    var japaneseImports: [ManagerWorldPlayer] { players.filter { ManagerJapanMarket.isJapanese($0.teamID) } }

    func importIsRegistered(_ id: UUID, through revision: Int) -> Bool {
        seasonRollover?.openingRegistration.contains(where: { $0.playerID == id }) == true
            || market?.receipts.contains(where: { $0.resultRevision <= revision && $0.deal?.playerID == id
                && $0.deal.map { ManagerJapanMarket.isJapanese($0.sellerID) } == true }) == true
    }

    @MainActor func playerOfferedBy(_ id: UUID, team: String) -> ManagerWorldPlayer? {
        if ManagerJapanMarket.isJapanese(team) {
            return ManagerJapanMarket.roster(team, in: self, through: revision).first { $0.id == id }
        }
        return ownedRoster(team).first { $0.id == id }
    }

    func hasRegistrationChanges(through revision: Int) -> Bool {
        !(seasonRollover?.openingRegistration.isEmpty ?? true) || market?.registrationChanged(through: revision) == true
    }

    func marketPlayers(_ original: [ManagerWorldPlayer], through revision: Int = .max,
                       registeredOnly: Bool = false) -> [ManagerWorldPlayer] {
        guard hasRegistrationChanges(through: revision) else {
            return japanMarket == nil ? original : original.filter { !ManagerJapanMarket.isJapanese($0.teamID) }
        }
        var updates = Dictionary(uniqueKeysWithValues: (seasonRollover?.openingRegistration ?? []).map { ($0.playerID, $0) })
        updates.merge(market?.rosterChanges(through: revision) ?? [:]) { _, newer in newer }
        return original.compactMap { player in
            guard let entry = updates[player.id] else {
                return ManagerJapanMarket.isJapanese(player.teamID) ? nil : player
            }
            if registeredOnly && !entry.active { return nil }
            var projected = player
            projected.teamID = entry.teamID; projected.number = entry.number
            return projected
        }
    }

    func canonicalMarketPlayers(_ adjusted: [ManagerWorldPlayer]) -> [ManagerWorldPlayer] {
        guard hasRegistrationChanges(through: revision) else { return adjusted }
        let identities = Dictionary(uniqueKeysWithValues: players.map { ($0.id, $0) })
        return adjusted.map { updated in
            guard let original = identities[updated.id] else { return updated }
            var result = updated
            result.teamID = original.teamID; result.number = original.number
            return result
        }
    }

    func ownedRoster(_ team: String) -> [ManagerWorldPlayer] {
        marketPlayers(players).filter { $0.teamID == team }
    }
}

enum ManagerTransferError: LocalizedError, Equatable {
    case closed, stale, noFinance, illegalRoster, insufficient, duplicate, pending, refused, invalid, futureBudget, futureShortfall(Int)
    var errorDescription: String? {
        switch self {
        case .closed: "이적시장 열림 상태와 관련 구단의 경기 진행 여부를 확인해 주세요."
        case .stale: "최신 선수단과 조건을 확인한 뒤 다시 시도해 주세요."
        case .noFinance: "날짜를 진행해 구단 재정 원장을 먼저 시작해 주세요."
        case .illegalRoster: "26명 등록 상한 또는 합법적인 타순·수비·선발 구성 조건을 충족하지 못했습니다. 예비 명단이나 다른 후보를 확인해 주세요."
        case .insufficient: "이적료와 남은 급여를 반영하면 한쪽 구단의 가용 자금 또는 급여 한도가 부족합니다."
        case .duplicate: "같은 선수의 진행 중 제안이 있습니다."
        case .pending: "게임 날짜를 한 번 이상 진행해 심사 결과를 확인해 주세요."
        case .refused: "구단 또는 선수가 이적료·주급·역할 조건을 수락하지 않았습니다."
        case .invalid: "선수 소속과 계약 조건을 확인해 주세요."
        case .futureBudget: "2028년 예산 미확정 · 견적 전용"
        case let .futureShortfall(amount): "2028년 급여 한도 부족 " + amount.formatted() + "원"
        }
    }
}

struct ManagerTransferBalance {
    let cash: Int
    let committed: Int
    let paid: Int
    let held: Int
    let heldPayroll: Int
    let payrollLimit: Int
    let feesIn: Int
    let feesOut: Int
    var remaining: Int { committed - paid }
    var available: Int { cash - remaining - held }
}

enum ManagerTransferQuoteLength: Int, CaseIterable {
    case current = 1, twoSeasons, threeSeasons

    func endYear(from year: Int) -> Int { year + rawValue - 1 }
}

struct ManagerTransferAnnualQuote: Equatable, Identifiable {
    let year: Int
    let days: Int
    let commitment: Int
    let payrollHeadroom: Int?
    var id: Int { year }
}

@MainActor enum ManagerTransferRules {
    static func window(_ year: Int) -> ClosedRange<String> { "\(year)-06-25"..."\(year)-07-05" }
    private static func seasonEnd(_ year: Int) -> String { "\(year)-12-31" }
    static let maxFee = 2_000_000_000
    static let maxWeekly = 30_000_000

    static func isOpen(_ world: ManagerWorld) -> Bool {
        guard world.leagueID == "domestic-first", window(world.seasonYear).contains(world.gameDate) else { return false }
        let completed = world.play?.completedFixtureIDs() ?? []
        let round = world.fixtures.filter { $0.round == 15 }
        return round.count == 5 && round.allSatisfy { completed.contains($0.id) }
    }

    static func allows(_ terms: ManagerTransferTerms, in world: ManagerWorld) -> Bool {
        isOpen(world) && (!ManagerJapanMarket.isJapanese(terms.sellerID)
            || ManagerJapanMarket.isOpen(in: world, on: world.gameDate))
    }

    static func legal(_ roster: [ManagerWorldPlayer]) -> Bool {
        let pitchers = roster.filter { $0.role == .pitcher }.count
        return roster.count <= 26 && pitchers >= 6 && roster.count - pitchers >= 9
            && Set(roster.map(\.number)).count == roster.count
            && Set(roster.filter { $0.role == .batter }.map(\.position)).isSuperset(of: Set(FieldPosition.allCases.map(\.rawValue)))
    }

    static func through(_ world: ManagerWorld, revision: Int) -> [ManagerTransferReceipt] {
        world.market?.receipts.filter { $0.resultRevision <= revision } ?? []
    }

    static func openOffers(in world: ManagerWorld, revision: Int = .max, on date: String? = nil) -> [ManagerTransferReceipt] {
        let revision = min(revision, world.revision), date = date ?? world.gameDate
        guard window(world.seasonYear).contains(date) else { return [] }
        let records = through(world, revision: revision)
        let consumed = Set(records.compactMap { entry -> UUID? in
            switch entry.command.action {
            case let .confirm(id, _), let .withdraw(id): id
            default: nil
            }
        })
        return records.filter { entry in
            if case let .offer(terms) = entry.command.action {
                return !consumed.contains(entry.id) && (!ManagerJapanMarket.isJapanese(terms.sellerID)
                    || ManagerJapanMarket.isOpen(in: world, on: date))
            }
            return false
        }
    }

    static func weeklyCommitment(_ weekly: Int, from date: String, seasonYear: Int = 2026) throws -> Int {
        let start = try GameDate(date)
        guard (1...maxWeekly).contains(weekly), start.year == seasonYear else { throw ManagerTransferError.invalid }
        let days = try start.days(to: GameDate("\(seasonYear + 1)-01-01"))
        return (weekly * days + 6) / 7
    }

    /// A quote without a world has no approved future ledger.
    static func annualQuote(_ weekly: Int, from date: String, length: ManagerTransferQuoteLength,
                            currentBudget: ManagerTransferBalance?, seasonYear: Int = 2026) throws -> [ManagerTransferAnnualQuote] {
        let firstCommitment = try weeklyCommitment(weekly, from: date, seasonYear: seasonYear)
        let firstDay = try GameDate(date)
        return try (firstDay.year...length.endYear(from: firstDay.year)).map { year in
            let current = year == firstDay.year
            let start = current ? firstDay : try GameDate("\(year)-01-01")
            let days = start.days(to: try GameDate("\(year + 1)-01-01"))
            let commitment = current ? firstCommitment : (weekly * days + 6) / 7
            let headroom = current ? currentBudget.map { $0.payrollLimit - $0.committed - $0.heldPayroll - commitment } : nil
            return ManagerTransferAnnualQuote(year: year, days: days, commitment: commitment, payrollHeadroom: headroom)
        }
    }

    static func offerForQuote(_ terms: ManagerTransferTerms, length: ManagerTransferQuoteLength,
                              in world: ManagerWorld) -> ManagerTransferAction? {
        guard terms.buyerID == world.controlledClubID,
              world.finances?.account(for: terms.buyerID) != nil else { return nil }
        var offer = terms
        switch length {
        case .current: offer.guaranteeThroughYear = nil
        case .twoSeasons:
            guard !ManagerJapanMarket.isJapanese(terms.sellerID), world.seasonYear == 2027, futureLimit(in: world, team: terms.buyerID) != nil else { return nil }
            offer.guaranteeThroughYear = 2028
        case .threeSeasons: return nil
        }
        return .offer(offer)
    }

    static func futureLimit(in world: ManagerWorld, team: String) -> Int? {
        guard world.seasonYear == 2027 else { return nil }
        return world.play?.receipts.lazy.compactMap(\.approvedFuturePayrollLimit).first?
            .clubs.first(where: { $0.teamID == team })?.limitWon
    }

    static func carryContracts(in world: ManagerWorld) -> [ManagerCarriedPlayerContract] {
        let latest = (world.market?.deals ?? []).reduce(into: [UUID: ManagerCarriedPlayerContract]()) { result, receipt in
            guard let deal = receipt.deal else { return }
            result[deal.playerID] = deal.guaranteeThroughYear == 2028 ? .init(dealID: receipt.id, terms: deal) : nil
        }
        return latest.values.sorted { $0.terms.playerID.uuidString < $1.terms.playerID.uuidString }
    }

    static func openingBaseSalaries(roster: [ManagerWorldPlayer], limit: Int,
                                    contracts: [ManagerCarriedPlayerContract]) -> [ManagerPlayerSalary] {
        let contracted = Set(contracts.map(\.terms.playerID))
        // Price the full roster first. Removing a guaranteed player's base salary must not redistribute it.
        return ManagerClubFinanceRules.annualSalaries(in: roster, total: limit).filter { !contracted.contains($0.playerID) }
    }

    static func futureHeadroom(for terms: ManagerTransferTerms, in world: ManagerWorld,
                               ignoring offerID: UUID? = nil) throws -> Int? {
        guard let limit = futureLimit(in: world, team: terms.buyerID) else { return nil }
        let carries = carryContracts(in: world).filter { $0.terms.buyerID == terms.buyerID && $0.terms.playerID != terms.playerID }
        var roster = world.ownedRoster(terms.buyerID).filter { $0.id != terms.playerID }
        guard let player = world.ownedRoster(terms.sellerID).first(where: { $0.id == terms.playerID }) else {
            throw ManagerTransferError.stale
        }
        roster.append(player)
        // Match the canonical player order used to re-price the opening roster.
        let order = Dictionary(uniqueKeysWithValues: world.players.enumerated().map { ($1.id, $0) })
        roster.sort { order[$0.id, default: 0] < order[$1.id, default: 0] }
        let base = openingBaseSalaries(roster: roster, limit: limit,
            contracts: carries + [.init(dealID: terms.playerID, terms: terms)])
        let expected = try ManagerClubFinances(startsOn: "2028-04-01", adoptedRevision: 0, accounts: [])
            .committed(for: .init(teamID: terms.buyerID, openingCash: 0, payrollLimit: limit, salaries: base))
        let holds = openOffers(in: world).compactMap { receipt -> ManagerTransferTerms? in
            guard receipt.id != offerID, case let .offer(hold) = receipt.command.action,
                  hold.buyerID == terms.buyerID, hold.guaranteeThroughYear == 2028 else { return nil }
            return hold
        }
        let fixed = try (carries.map(\.terms) + holds + [terms]).reduce(0) {
            try $0 + weeklyCommitment($1.weekly, from: "2028-01-01", seasonYear: 2028)
        }
        return limit - expected - fixed
    }

    static func annualQuote(for terms: ManagerTransferTerms, length: ManagerTransferQuoteLength, in world: ManagerWorld,
                            currentBudget: ManagerTransferBalance?, ignoring offerID: UUID? = nil) throws -> [ManagerTransferAnnualQuote] {
        let rows = try annualQuote(terms.weekly, from: world.gameDate, length: length,
                                   currentBudget: currentBudget, seasonYear: world.seasonYear)
        guard world.seasonYear == 2027, length != .current else { return rows }
        let room = try futureHeadroom(for: terms, in: world, ignoring: offerID)
        return rows.map { row in
            guard row.year == 2028 else { return row }
            return .init(year: row.year, days: row.days, commitment: row.commitment, payrollHeadroom: room)
        }
    }

    private struct PayPeriod {
        let playerID: UUID
        let team: String
        let rate: Int
        let denominator: Int
        let start: GameDate
        var end: GameDate
        func through(_ day: GameDate) -> Int {
            let elapsed = max(0, start.days(to: min(end, day.adding(days: 1))))
            let cutoff = day.adding(days: 1)
            let finalRounding = cutoff > end || (cutoff == end && end.description.hasSuffix("-01-01"))
            return (rate * elapsed + (finalRounding ? denominator - 1 : 0)) / denominator
        }
    }

    private static func periods(in world: ManagerWorld, through revision: Int,
                                includingJapaneseTeam team: String? = nil) throws -> [PayPeriod] {
        guard let finance = world.finances, finance.adoptedRevision <= revision else { throw ManagerTransferError.noFinance }
        let start = try GameDate(finance.startsOn), end = try GameDate("\(world.seasonYear + 1)-01-01")
        let days = try GameDate("\(world.seasonYear)-01-01").days(to: end)
        var periods = finance.accounts.flatMap { team in
            team.salaries.map { PayPeriod(playerID: $0.playerID, team: team.teamID, rate: $0.annualWon,
                denominator: days, start: start, end: end) }
        }
        if let contracts = world.seasonRollover?.carriedContracts {
            let january = try GameDate("\(world.seasonYear)-01-01")
            periods.append(contentsOf: contracts.map {
                .init(playerID: $0.terms.playerID, team: $0.terms.buyerID, rate: $0.terms.weekly,
                      denominator: 7, start: january, end: end)
            })
        }
        let records = through(world, revision: revision)
        let foreignSales = records.compactMap(\.deal).filter { ManagerJapanMarket.isJapanese($0.sellerID) }
        let january = try GameDate("\(world.seasonYear)-01-01")
        func addJapanPeriod(_ player: ManagerWorldPlayer) {
            periods.append(.init(playerID: player.id, team: player.teamID,
                rate: ManagerJapanMarket.salary(for: player), denominator: days, start: january, end: end))
        }
        if let team {
            ManagerJapanMarket.roster(team, in: world, through: revision).forEach(addJapanPeriod)
        }
        if !foreignSales.isEmpty {
            let values = Dictionary(uniqueKeysWithValues: world.japaneseImports.map { ($0.id, $0) })
            for terms in foreignSales {
                guard let player = values[terms.playerID], let seed = ManagerJapanMarket.seedPlayer(
                    seed: world.seed, team: terms.sellerID, number: player.number) else {
                    throw ManagerTransferError.invalid
                }
                addJapanPeriod(seed)
            }
        }
        for receipt in records {
            guard let deal = receipt.deal else { continue }
            let date = try GameDate(receipt.command.date)
            guard let index = periods.lastIndex(where: { $0.team == deal.sellerID && $0.playerID == deal.playerID && $0.end == end }),
                  date >= periods[index].start else { throw ManagerTransferError.invalid }
            periods[index].end = date
            periods.append(.init(playerID: deal.playerID, team: deal.buyerID, rate: deal.weekly,
                                 denominator: 7, start: date, end: end))
        }
        return periods
    }

    private static func coachSpent(in world: ManagerWorld, team: String, revision: Int) -> Int {
        guard team == world.controlledClubID else { return 0 }
        return (world.coachStaff?.presetCommands ?? []).reduce(0) { total, entry in
            if entry.expectedRevision >= (world.seasonRollover?.resultRevision ?? 0), entry.expectedRevision < revision, case let .upgrade(result) = entry.action { return total + result.quote.costWon }
            return total
        }
    }

    static func balance(in world: ManagerWorld, team: String, through revision: Int = .max,
                        on date: String? = nil, ignoring offerID: UUID? = nil, ignoringCoachSpend: Bool = false) throws -> ManagerTransferBalance {
        guard let finance = world.finances else { throw ManagerTransferError.noFinance }
        let japan = ManagerJapanMarket.isJapanese(team)
        let account = finance.account(for: team)
        let overseas = japan ? (world.japanMarket ?? ManagerJapanMarket.make(year: world.seasonYear)) : nil
        guard let openingCash = account?.openingCash ?? overseas?.openingCash[team],
              let limit = account?.payrollLimit ?? (japan ? ManagerJapanMarket.payrollLimit : nil) else {
            throw ManagerTransferError.noFinance
        }
        let revision = min(revision, world.revision)
        let periods = try periods(in: world, through: revision, includingJapaneseTeam: japan ? team : nil).filter { $0.team == team }
        let opening = world.seasonRollover?.budgets.first { $0.account.teamID == team }
        let openingPaid = japan ? 0 : opening?.preseasonPayroll ?? 0
        let cutoff = japan ? nil : world.seasonRollover?.preseasonPaidThrough
        let last = try (finance.payroll.last(where: { $0.resultRevision <= revision })?.paidThrough ?? cutoff).map { try GameDate($0) }
        let paid = last.map { day in periods.reduce(0) { $0+$1.through(day) } } ?? 0
        let end = try GameDate(seasonEnd(world.seasonYear))
        let committed = periods.reduce(0) { $0+$1.through(end) }
        let deals = through(world, revision: revision).compactMap(\.deal)
        let received = deals.filter { $0.sellerID == team }.reduce(0) { $0+$1.fee }
        let sent = deals.filter { $0.buyerID == team }.reduce(0) { $0+$1.fee }
        let onDate = date ?? (revision == world.revision ? world.gameDate : world.play?.receipts.last(where: { $0.resultRevision <= revision })?.resultingGameDate ?? world.startDate)
        let holds = try openOffers(in: world, revision: revision, on: onDate).filter { $0.id != offerID }.reduce(into: (fees:0, wages:0)) { value, receipt in
            guard case let .offer(terms) = receipt.command.action, terms.buyerID == team else { return }
            value.fees += terms.fee
            value.wages += try weeklyCommitment(terms.weekly, from: receipt.command.date, seasonYear: world.seasonYear)
        }
        let cash = openingCash + received - sent - (paid - openingPaid)
            - (ignoringCoachSpend ? 0 : coachSpent(in: world, team: team, revision: revision))
        return .init(cash: cash, committed: committed, paid: paid, held: holds.fees + holds.wages, heldPayroll: holds.wages,
                     payrollLimit: limit, feesIn: received, feesOut: sent)
    }

    static func monthlyPayroll(in world: ManagerWorld, team: String) throws -> [ManagerMonthlyPayroll] {
        guard let finance = world.finances else { throw ManagerTransferError.noFinance }
        let periods = try periods(in: world, through: world.revision).filter { $0.team == team }
        let cutoff = try world.seasonRollover?.preseasonPaidThrough.map { try GameDate($0) }
        var previous = cutoff.map { day in periods.reduce(0) { $0 + $1.through(day) } } ?? 0
        let paid = Set(finance.payroll.map(\.paidThrough))
        return try ManagerClubFinanceRules.paymentDates(starting: finance.startsOn).map { day in
            let total = periods.reduce(0) { $0+$1.through(day) }
            defer { previous = total }
            return .init(date: day.description, total: total-previous, paid: paid.contains(day.description))
        }
    }

    static func playerPayroll(in world: ManagerWorld, team: String, month: String) throws -> [UUID: Int] {
        guard let finance = world.finances else { throw ManagerTransferError.noFinance }
        let months = try ManagerClubFinanceRules.paymentDates(starting: finance.startsOn)
        guard let index = months.firstIndex(where: { $0.description == month }) else { return [:] }
        let day = months[index]
        let previous = index > 0 ? months[index-1] : try world.seasonRollover?.preseasonPaidThrough.map { try GameDate($0) }
        return try periods(in: world, through: world.revision).filter { $0.team == team }.reduce(into: [:]) { result, period in
            let amount = period.through(day) - (previous.map { period.through($0) } ?? 0)
            if amount > 0 { result[period.playerID, default: 0] += amount }
        }
    }

    static func conditions(for player: ManagerWorldPlayer, in world: ManagerWorld, buyer: String) -> ManagerTransferTerms {
        let values = player.role == .pitcher ? [player.abilities.velocity, player.abilities.control, player.abilities.stamina]
            : [player.abilities.contact, player.abilities.power, player.abilities.defense]
        let score = Int(values.reduce(0,+)/Double(values.count))
        let annual = ManagerJapanMarket.isJapanese(player.teamID) ? ManagerJapanMarket.salary(for: player)
            : world.finances?.accounts.lazy.flatMap(\.salaries).first(where: { $0.playerID == player.id })?.annualWon ?? 100_000_000
        return .init(playerID: player.id, buyerID: buyer, sellerID: player.teamID,
                     fee: (30 + score) * 1_000_000, weekly: max(200_000, annual / 52 / 10_000 * 10_000),
                     role: ManagerTransferRole.choices(for: player)[0])
    }

    static func incomingID(_ offer: ManagerTransferTerms, seasonYear: Int = 2026) -> UUID {
        ManagerWorldGeneration.identity("manager-transfer-incoming/\(seasonYear)/" + offer.buyerID + "/" + offer.playerID.uuidString)
    }

    static func incoming(in world: ManagerWorld) -> [ManagerTransferTerms] {
        guard isOpen(world), world.finances != nil else { return [] }
        let used = Set((world.market?.receipts ?? []).compactMap { record -> UUID? in
            switch record.command.action {
            case let .reject(id): return id
            case let .accept(terms): return incomingID(terms, seasonYear: world.seasonYear)
            default: return nil
            }
        })
        return Array(world.ownedRoster(world.controlledClubID).suffix(10).compactMap { player in
            let targets = world.rules.teamIDs.filter { $0 != player.teamID }
            for buyer in targets {
                let terms = conditions(for: player, in: world, buyer: buyer)
                if !used.contains(incomingID(terms, seasonYear: world.seasonYear)), (try? proposedChanges(terms,in: world)) != nil,
                   (try? requireBudget(terms, in: world)) != nil { return terms }
            }
            return nil as ManagerTransferTerms?
        }.prefix(3))
    }

    private static func requireTerms(_ terms: ManagerTransferTerms, in world: ManagerWorld) throws -> ManagerWorldPlayer {
        let japan = ManagerJapanMarket.isJapanese(terms.sellerID)
        guard terms.buyerID != terms.sellerID, world.rules.teamIDs.contains(terms.buyerID),
              japan ? (terms.buyerID == world.controlledClubID && terms.guaranteeThroughYear == nil)
                    : (world.rules.teamIDs.contains(terms.sellerID) && [terms.buyerID, terms.sellerID].contains(world.controlledClubID)),
              (0...maxFee).contains(terms.fee), (1...maxWeekly).contains(terms.weekly),
              let player = world.playerOfferedBy(terms.playerID, team: terms.sellerID),
              ManagerTransferRole.choices(for: player).contains(terms.role) else { throw ManagerTransferError.invalid }
        return player
    }

    private static func requireFutureBudget(_ terms: ManagerTransferTerms, in world: ManagerWorld,
                                            ignoring offerID: UUID? = nil) throws {
        guard let year = terms.guaranteeThroughYear else { return }
        guard world.seasonYear == 2027, year == 2028, terms.buyerID == world.controlledClubID else {
            throw ManagerTransferError.invalid
        }
        guard let headroom = try futureHeadroom(for: terms, in: world, ignoring: offerID) else {
            throw ManagerTransferError.futureBudget
        }
        guard headroom >= 0 else { throw ManagerTransferError.futureShortfall(-headroom) }
    }

    static func requireBudget(_ terms: ManagerTransferTerms, in world: ManagerWorld, ignoring offerID: UUID? = nil) throws {
        let newWages = try weeklyCommitment(terms.weekly, from: world.gameDate, seasonYear: world.seasonYear)
        let buyer = try balance(in: world, team: terms.buyerID, ignoring: offerID)
        guard buyer.available >= terms.fee + newWages,
              buyer.committed + buyer.heldPayroll + newWages <= buyer.payrollLimit else { throw ManagerTransferError.insufficient }
        try requireFutureBudget(terms, in: world, ignoring: offerID)
    }

    static func releasedSalary(for terms: ManagerTransferTerms, in world: ManagerWorld) throws -> Int {
        let end = try GameDate(seasonEnd(world.seasonYear)), date = try GameDate(world.gameDate)
        return try periods(in: world, through: world.revision,
            includingJapaneseTeam: ManagerJapanMarket.isJapanese(terms.sellerID) ? terms.sellerID : nil).filter {
            $0.playerID == terms.playerID && $0.team == terms.sellerID && $0.end > date
        }.reduce(0) { total, period in
            var closed = period
            closed.end = date
            return total + period.through(end) - closed.through(end)
        }
    }

    private static func registration(_ player: ManagerWorldPlayer, active: Bool) -> ManagerTransferRegistration {
        .init(playerID: player.id, teamID: player.teamID, number: player.number, active: active)
    }

    static func proposedChanges(_ terms: ManagerTransferTerms, in world: ManagerWorld) throws -> [ManagerTransferRegistration] {
        var player = try requireTerms(terms, in: world)
        let seller = (ManagerJapanMarket.isJapanese(terms.sellerID)
            ? ManagerJapanMarket.roster(terms.sellerID, in: world, through: world.revision)
            : world.roster(terms.sellerID)).filter { $0.id != player.id }
        guard legal(seller) else { throw ManagerTransferError.illegalRoster }
        let buyer = world.roster(terms.buyerID)
        player.teamID = terms.buyerID
        let selected: ManagerWorldPlayer?
        if let id = terms.buyerReserveID {
            guard terms.buyerID == world.controlledClubID, let reserved = buyer.first(where: { $0.id == id }) else {
                throw ManagerTransferError.illegalRoster
            }
            selected = reserved
        } else if buyer.count >= 26 {
            guard terms.buyerID != world.controlledClubID else { throw ManagerTransferError.illegalRoster }
            selected = buyer.reversed().filter { $0.position == player.position }.first { candidate in
                legal(buyer.filter { $0.id != candidate.id } + [playerWithNumber(player,candidate.number)])
            }
            guard selected != nil else { throw ManagerTransferError.illegalRoster }
        } else { selected = nil }
        let remaining = buyer.filter { $0.id != selected?.id }
        let used = Set(remaining.map(\.number))
        guard let number = (1...26).first(where: { !used.contains($0) }) else { throw ManagerTransferError.illegalRoster }
        player.number = number
        guard legal(remaining + [player]) else { throw ManagerTransferError.illegalRoster }
        return (selected.map { [registration($0,active:false)] } ?? []) + [registration(player,active:true)]
    }

    private static func playerWithNumber(_ p: ManagerWorldPlayer, _ number: Int) -> ManagerWorldPlayer {
        var copy = p; copy.number = number; return copy
    }

    static func apply(_ command: ManagerTransferCommand, to world: ManagerWorld) throws -> ManagerWorld {
        if let old = world.market?.receipts.first(where: { $0.id == command.id }) {
            guard old.command == command else { throw ManagerTransferError.stale }
            return world
        }
        guard command.revision >= 0, command.revision < Int.max, command.revision == world.revision,
              command.date == world.gameDate else { throw ManagerTransferError.stale }
        guard isOpen(world), world.play?.activeMatch == nil else { throw ManagerTransferError.closed }
        guard world.finances != nil else { throw ManagerTransferError.noFinance }
        let existing = openOffers(in: world)
        var deal: ManagerTransferTerms?, changes: [ManagerTransferRegistration] = []
        var overseasImport: ManagerWorldPlayer?, adoptJapan = false
        switch command.action {
        case let .offer(terms):
            guard allows(terms, in: world) else { throw ManagerTransferError.closed }
            _ = try requireTerms(terms, in: world)
            adoptJapan = ManagerJapanMarket.isJapanese(terms.sellerID) && world.japanMarket == nil
            guard !existing.contains(where: { if case let .offer(other) = $0.command.action { other.playerID == terms.playerID } else { false } }) else {
                throw ManagerTransferError.duplicate
            }
            try requireBudget(terms, in: world)
            _ = try proposedChanges(terms, in: world)
        case let .confirm(id, reserve):
            guard let entry = existing.first(where: { $0.id == id }), case var .offer(terms) = entry.command.action else { throw ManagerTransferError.stale }
            guard entry.command.date < world.gameDate else { throw ManagerTransferError.pending }
            guard allows(terms, in: world) else { throw ManagerTransferError.closed }
            let player = try requireTerms(terms, in: world)
            let asking = conditions(for: player, in: world, buyer: terms.buyerID)
            guard terms.weekly >= asking.weekly,
                  terms.buyerID == world.controlledClubID ? terms.fee >= asking.fee : terms.fee <= asking.fee * 11 / 10 else {
                throw ManagerTransferError.refused
            }
            terms.buyerReserveID = reserve ?? terms.buyerReserveID
            try requireBudget(terms, in: world, ignoring: id)
            changes = try proposedChanges(terms, in: world); deal = terms
            if ManagerJapanMarket.isJapanese(terms.sellerID) {
                guard world.japanMarket != nil, !world.players.contains(where: { $0.id == player.id }) else {
                    throw ManagerTransferError.invalid
                }
                overseasImport = player
            }
        case let .accept(terms):
            guard incoming(in: world).contains(terms) else { throw ManagerTransferError.stale }
            try requireBudget(terms, in: world)
            changes = try proposedChanges(terms,in:world); deal = terms
        case let .withdraw(id):
            guard existing.contains(where: { $0.id == id }) else { throw ManagerTransferError.stale }
        case let .reject(id):
            guard incoming(in: world).contains(where: { incomingID($0, seasonYear: world.seasonYear) == id }) else { throw ManagerTransferError.stale }
        case let .register(id, replacing):
            changes = try registrationChanges(id, replacing: replacing, in: world)
        }
        var next = world
        if adoptJapan { next.japanMarket = ManagerJapanMarket.make(year: world.seasonYear) }
        if let overseasImport { next.players.append(overseasImport) }
        var market = world.market ?? ManagerTransferMarket()
        market.receipts.append(.init(command: command, deal: deal, registrations: changes))
        next.market = market
        next.revision += 1
        return next
    }

    private static func registrationChanges(_ id: UUID, replacing: UUID?, in world: ManagerWorld) throws -> [ManagerTransferRegistration] {
            let own = world.controlledClubID, roster = world.roster(own)
            guard var player = world.ownedRoster(own).first(where: { $0.id == id }),
                  !roster.contains(where: { $0.id == id }) else { throw ManagerTransferError.illegalRoster }
            let outgoing = roster.first { $0.id == replacing }
            guard replacing == nil || outgoing != nil else { throw ManagerTransferError.illegalRoster }
            let remaining = roster.filter { $0.id != outgoing?.id }, used = Set(remaining.map(\.number))
            guard let number = (1...26).first(where: { !used.contains($0) }) else { throw ManagerTransferError.illegalRoster }
            player.number = number
            guard legal(remaining + [player]) else { throw ManagerTransferError.illegalRoster }
            return (outgoing.map { [registration($0,active:false)] } ?? []) + [registration(player,active:true)]
    }

    static func validate(in world: ManagerWorld) throws {
        guard let market = world.market else { return }
        guard market.version == 1, !market.receipts.isEmpty, world.finances != nil else { throw ManagerTransferError.invalid }
        var previous = -1, date = window(world.seasonYear).lowerBound, ids = Set<UUID>(), taken = Set<UUID>()
        var projected = world
        projected.market = ManagerTransferMarket()
        let allIDs = Set(world.players.map(\.id))
        let otherIDs = Set((world.play?.receipts.map(\.id) ?? []) + (world.preparation?.commandIDs ?? [])
            + (world.training?.receipts.map(\.id) ?? []) + (world.coachStaff?.presetCommands?.map(\.id) ?? []))
        for record in market.receipts {
            let command = record.command
            guard ids.insert(command.id).inserted, !otherIDs.contains(command.id), command.revision > previous, command.revision < world.revision,
                  world.finances.map({ $0.adoptedRevision <= command.revision }) == true,
                  world.play?.matches.contains(where: { $0.startedRevision <= command.revision &&
                      ($0.completedRevision ?? Int.max) > command.revision }) != true,
                  command.date >= date, command.date <= world.gameDate, window(world.seasonYear).contains(command.date),
                  record.registrations.count <= 2, Set(record.registrations.map(\.playerID)).count == record.registrations.count,
                  record.registrations.allSatisfy({ allIDs.contains($0.playerID) && world.rules.teamIDs.contains($0.teamID)
                      && (1...26).contains($0.number) }) else { throw ManagerTransferError.invalid }
            projected.gameDate = command.date; projected.revision = command.revision
            switch command.action {
            case let .offer(terms):
                _ = try requireTerms(terms,in:projected)
                if ManagerJapanMarket.isJapanese(terms.sellerID) {
                    guard world.japanMarket != nil, ManagerJapanMarket.isOpen(in: world, on: command.date) else {
                        throw ManagerTransferError.invalid
                    }
                }
                if terms.guaranteeThroughYear != nil {
                    let historical = world.play?.receipts.first { $0.approvedFuturePayrollLimit != nil }?.resultRevision
                    guard historical.map({ $0 <= command.revision }) == true,
                          world.seasonYear == 2027, terms.guaranteeThroughYear == 2028,
                          terms.buyerID == world.controlledClubID else { throw ManagerTransferError.invalid }
                }
                guard record.deal == nil && record.registrations.isEmpty else { throw ManagerTransferError.invalid }
            case let .confirm(id,reserve):
                guard taken.insert(id).inserted, let entry = projected.market?.receipts.first(where: { $0.id == id }),
                      entry.command.date < command.date, case var .offer(terms) = entry.command.action else { throw ManagerTransferError.invalid }
                if ManagerJapanMarket.isJapanese(terms.sellerID) {
                    guard ManagerJapanMarket.isOpen(in: world, on: command.date) else { throw ManagerTransferError.invalid }
                }
                terms.buyerReserveID = reserve ?? terms.buyerReserveID
                guard record.deal == terms, record.registrations == (try proposedChanges(terms,in:projected)) else { throw ManagerTransferError.invalid }
            case let .accept(terms):
                guard terms.sellerID == world.controlledClubID, taken.insert(incomingID(terms, seasonYear: world.seasonYear)).inserted,
                      terms.guaranteeThroughYear == nil,
                      record.deal == terms, record.registrations == (try proposedChanges(terms,in:projected)) else { throw ManagerTransferError.invalid }
            case let .withdraw(id):
                guard taken.insert(id).inserted,
                      projected.market?.receipts.contains(where: { entry in
                          guard entry.id == id, case .offer = entry.command.action else { return false }
                          return true
                      }) == true,
                      record.deal == nil && record.registrations.isEmpty else { throw ManagerTransferError.invalid }
            case let .reject(id):
                guard taken.insert(id).inserted && record.deal == nil && record.registrations.isEmpty else { throw ManagerTransferError.invalid }
            case let .register(id,replacing):
                guard record.deal == nil, record.registrations == (try registrationChanges(id,replacing:replacing,in:projected)) else {
                    throw ManagerTransferError.invalid
                }
            }
            projected.market?.receipts.append(record)
            previous = command.revision; date = command.date
        }
    }
}

@MainActor extension ManagerWorldStore {
    func transfer(_ command: ManagerTransferCommand, for career: ManagerCareer) throws -> ManagerWorld {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        let next = try ManagerTransferRules.apply(command, to: current)
        if next.revision != current.revision { try commit(next, for: career, expectedRevision: current.revision) }
        return next
    }
}
