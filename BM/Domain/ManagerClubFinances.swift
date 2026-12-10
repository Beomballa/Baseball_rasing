import Foundation

struct ManagerPlayerSalary: Codable, Equatable, Identifiable {
    let playerID: UUID
    let annualWon: Int
    var id: UUID { playerID }
}

struct ManagerClubFunding: Codable, Equatable {
    let teamID: String
    let openingCash: Int
    let payrollLimit: Int
    let salaries: [ManagerPlayerSalary]
}

struct ManagerPayrollEntry: Codable, Equatable {
    let paidThrough: String
    let resultRevision: Int
}

struct ManagerYearEndPayrollCommand: Codable, Equatable, Identifiable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
}

struct ManagerYearEndPayrollReceipt: Codable, Equatable {
    let command: ManagerYearEndPayrollCommand
    let monthEnds: [String]
    var resultRevision: Int { command.expectedRevision + 1 }
    static let closingDate = "2028-12-31"
}

struct ManagerClubFinances: Codable, Equatable {
    var version = 1
    let startsOn: String
    let adoptedRevision: Int
    let accounts: [ManagerClubFunding]
    var payroll: [ManagerPayrollEntry] = []
    var yearEnd: ManagerYearEndPayrollReceipt? = nil

    func account(for teamID: String) -> ManagerClubFunding? {
        accounts.first { $0.teamID == teamID }
    }

    func committed(for account: ManagerClubFunding) throws -> Int {
        let start = try GameDate(startsOn)
        let yearStart = try GameDate("\(start.year)-01-01"), nextYear = try GameDate("\(start.year + 1)-01-01")
        let span = start.days(to: nextYear), yearDays = yearStart.days(to: nextYear)
        return account.salaries.reduce(0) { $0 + ($1.annualWon * span + yearDays - 1) / yearDays }
    }

    func monthlyPayroll(for account: ManagerClubFunding) throws -> [ManagerMonthlyPayroll] {
        let months = try ManagerClubFinanceRules.paymentDates(starting: startsOn)
        let schedules = try account.salaries.map { try ManagerClubFinanceRules.schedule(for: $0, starting: startsOn, months: months) }
        let posted = Set(payroll.map(\.paidThrough))
        return months.enumerated().map { index, month in
            let total = schedules.reduce(0) { $0 + $1[index] }
            return ManagerMonthlyPayroll(date: month.description, total: total, paid: posted.contains(month.description))
        }
    }

    func playerPayroll(for account: ManagerClubFunding, month: String) throws -> [UUID: Int] {
        let months = try ManagerClubFinanceRules.paymentDates(starting: startsOn)
        guard let index = months.firstIndex(where: { $0.description == month }) else { return [:] }
        return Dictionary(uniqueKeysWithValues: try account.salaries.map { salary in
            let amounts = try ManagerClubFinanceRules.schedule(for: salary, starting: startsOn, months: months)
            return (salary.playerID, amounts[index])
        })
    }

    @MainActor func validate(in world: ManagerWorld) throws {
        if let bridge = world.seasonRollover {
            let months = Set(try ManagerClubFinanceRules.paymentDates(starting: startsOn).map(\.description))
            var expected = (world.play?.receipts ?? []).flatMap { ManagerClubFinanceRules.entries(for: $0, in: months) }
            if let yearEnd {
                guard world.canReview2028Payroll,
                      yearEnd.command.expectedGameDate == world.gameDate,
                      yearEnd.command.expectedRevision >= adoptedRevision, yearEnd.command.expectedRevision < Int.max,
                      yearEnd.resultRevision <= world.revision,
                      world.play?.receipts.last.map({ $0.resultRevision <= yearEnd.command.expectedRevision }) == true,
                      yearEnd.monthEnds == months.subtracting(expected.map(\.paidThrough)).sorted(),
                      !yearEnd.monthEnds.isEmpty,
                      !ManagerClubFinanceRules.hasOtherCommand(yearEnd.command.id, in: world) else {
                    throw ManagerWorldError.invalidFile
                }
                expected += yearEnd.monthEnds.map { .init(paidThrough: $0, resultRevision: yearEnd.resultRevision) }
            }
            guard version == 1, bridge.resultRevision == adoptedRevision, startsOn == bridge.openingDate,
                  accounts == bridge.budgets.map(\.account), payroll == expected else { throw ManagerWorldError.invalidFile }
            return
        }
        guard yearEnd == nil, version == 1, world.leagueID == "domestic-first", adoptedRevision > 0,
              adoptedRevision <= world.revision, accounts.map(\.teamID) == world.rules.teamIDs,
              let origin = world.play?.receipts.first(where: { $0.resultRevision == adoptedRevision }),
              case .date = origin.command, startsOn == origin.command.expectedGameDate,
              startsOn == origin.closedDates.first,
              startsOn >= world.startDate, startsOn < world.gameDate else {
            throw ManagerWorldError.invalidFile
        }
        let bands = ManagerClubFinanceRules.openingBudgets(count: accounts.count)
        let rosters = Dictionary(grouping: world.players, by: \.teamID)
        for (index, account) in accounts.enumerated() {
            let roster = (rosters[account.teamID] ?? []).sorted { $0.number < $1.number }
            let funding = bands[index]
            guard account.openingCash == funding.cash, account.payrollLimit == funding.payroll,
                  account.salaries.map(\.playerID) == roster.map(\.id),
                  account.salaries.allSatisfy({ (1...funding.payroll).contains($0.annualWon) }),
                  account.salaries.reduce(0, { $0 + $1.annualWon }) == funding.payroll else {
                throw ManagerWorldError.invalidFile
            }
        }
        let months = Set(try ManagerClubFinanceRules.paymentDates(starting: startsOn).map(\.description))
        let dated = world.play?.receipts.filter { $0.resultRevision >= adoptedRevision } ?? []
        let expected = dated.flatMap { ManagerClubFinanceRules.entries(for: $0, in: months) }
        guard payroll == expected else { throw ManagerWorldError.invalidFile }
    }
}

extension ManagerWorld {
    /// Accounting is separate from the game calendar. This gate also supports read-only review after closing.
    var canReview2028Payroll: Bool {
        guard seasonYear == 2028, leagueID == "domestic-first", finances != nil,
              fixtures.count == 150, let play, play.activeMatch == nil,
              let final = fixtures.last.flatMap({ try? GameDate($0.date) }),
              gameDate == final.adding(days: 1).description else { return false }
        return play.matches.count == fixtures.count && play.completedFixtureIDs() == Set(fixtures.map(\.id))
    }
}

struct ManagerMonthlyPayroll: Identifiable {
    let date: String
    let total: Int
    let paid: Bool
    var id: String { date }
}

enum ManagerClubFinanceRules {
    static func hasOtherCommand(_ id: UUID, in world: ManagerWorld) -> Bool {
        world.seasonRollover?.command.id == id
            || world.play?.receipts.contains(where: { $0.id == id }) == true
            || world.market?.receipts.contains(where: { $0.id == id }) == true
            || world.preparation?.commandIDs.contains(id) == true
            || world.training?.receipts.contains(where: { $0.id == id }) == true
            || world.coachStaff?.presetCommands?.contains(where: { $0.id == id }) == true
    }

    static func settle2028Payroll(_ command: ManagerYearEndPayrollCommand, in world: ManagerWorld) throws -> ManagerWorld {
        guard world.canReview2028Payroll, var finance = world.finances, finance.yearEnd == nil,
              world.revision == command.expectedRevision, world.revision < Int.max,
              world.gameDate == command.expectedGameDate, !hasOtherCommand(command.id, in: world) else {
            throw ManagerWorldError.conflict
        }
        let paid = Set(finance.payroll.map(\.paidThrough))
        let months = try paymentDates(starting: finance.startsOn).map(\.description).filter { !paid.contains($0) }
        guard !months.isEmpty else { throw ManagerWorldError.conflict }
        let receipt = ManagerYearEndPayrollReceipt(command: command, monthEnds: months)
        finance.yearEnd = receipt
        finance.payroll += months.map { .init(paidThrough: $0, resultRevision: receipt.resultRevision) }
        var next = world
        next.finances = finance
        next.revision = receipt.resultRevision
        return next
    }

    /// Domestic game amounts follow the authored opening-budget bands; no live club figures.
    static func openingBudgets(count: Int) -> [(cash: Int, payroll: Int)] {
        let indices = Array(0..<count)
        func prestige(_ index: Int) -> Int { (index * 37 + 73) % 91 + 9 }
        func priorForm(_ index: Int) -> Int { prestige(index) + 3 * ((index * 71 + 41) % 101) }
        let ranks = indices.sorted { priorForm($0) == priorForm($1) ? $0 < $1 : priorForm($0) > priorForm($1) }
        return indices.map { index in
            let performance = 1 - Double(ranks.firstIndex(of: index) ?? 0) / Double(max(1, count - 1))
            let backing = Double((index * 43 + 47) % 101) / 100
            let measure = 0.50 * backing + 0.30 * Double(prestige(index)) / 100 + 0.20 * performance
            let thousands = measure < 0.5
                ? 4_400_000 + (12_250_000 - 4_400_000) * (measure * 2)
                : 12_250_000 + (13_200_000 - 12_250_000) * ((measure - 0.5) * 2)
            let payroll = Int(thousands.rounded()) * 1_000
            let cash = ((payroll / 1_000 * 100 + 42) / 84) * 1_000
            return (cash, payroll)
        }
    }

    static func annualSalaries(in roster: [ManagerWorldPlayer], total: Int) -> [ManagerPlayerSalary] {
        let weights = roster.map { player in
            let a = player.abilities
            let values = player.role == .pitcher ? [a.velocity, a.control, a.stuff, a.breaking, a.stamina, a.mental]
                : [a.contact, a.power, a.discipline, a.speed, a.defense, a.arm, a.mental]
            let average = max(1, Int(values.reduce(0, +) / Double(values.count)))
            return average * average
        }
        let sum = weights.reduce(0, +)
        var distributed = 0
        return roster.indices.map { index in
            let amount = index == roster.count - 1 ? total - distributed : total * weights[index] / sum
            distributed += amount
            return ManagerPlayerSalary(playerID: roster[index].id, annualWon: amount)
        }
    }

    static func planned(in world: ManagerWorld) -> ManagerClubFinances? {
        guard world.leagueID == "domestic-first", world.revision < Int.max else { return nil }
        let budgets = openingBudgets(count: world.rules.teamIDs.count)
        let accounts = zip(world.rules.teamIDs, budgets).map { team, budget in
            let roster = world.roster(team).sorted { $0.number < $1.number }
            return ManagerClubFunding(teamID: team, openingCash: budget.cash, payrollLimit: budget.payroll,
                                     salaries: annualSalaries(in: roster, total: budget.payroll))
        }
        return ManagerClubFinances(startsOn: world.gameDate, adoptedRevision: world.revision + 1, accounts: accounts)
    }

    /// Compute the next ledger from a validated pre-command world. Views and retries never call this to write.
    static func closing(_ receipt: ManagerPlayReceipt, from world: ManagerWorld) throws -> ManagerClubFinances? {
        guard case .date = receipt.command, world.leagueID == "domestic-first" else { return world.finances }
        guard receipt.closedDates.first == world.gameDate, receipt.resultRevision == world.revision + 1,
              var finance = world.finances ?? planned(in: world) else { throw ManagerWorldError.invalidFile }
        finance.payroll.append(contentsOf: entries(for: receipt, in: Set(try paymentDates(starting: finance.startsOn).map(\.description))))
        return finance
    }

    static func entries(for receipt: ManagerPlayReceipt, in months: Set<String>) -> [ManagerPayrollEntry] {
        guard case .date = receipt.command else { return [] }
        return receipt.closedDates.filter(months.contains).map {
            ManagerPayrollEntry(paidThrough: $0, resultRevision: receipt.resultRevision)
        }
    }

    static func paymentDates(starting text: String) throws -> [GameDate] {
        let start = try GameDate(text), year = start.year
        return try (1...12).map { m in
            try m == 12 ? GameDate("\(year)-12-31")
                : GameDate(String(format: "%04d-%02d-01", year, m + 1)).adding(days: -1)
        }.filter { $0 >= start }
    }

    static func schedule(for salary: ManagerPlayerSalary, starting text: String, months: [GameDate]) throws -> [Int] {
        let start = try GameDate(text)
        let yearStart = try GameDate("\(start.year)-01-01")
        let nextYear = try GameDate("\(start.year + 1)-01-01")
        let yearDays = yearStart.days(to: nextYear)
        var allocated = 0
        return months.map { day in
            let closingDays = start.days(to: day.adding(days: 1))
            let numerator = salary.annualWon * closingDays
            let cumulative = (numerator + (day == months.last ? yearDays - 1 : 0)) / yearDays
            defer { allocated = cumulative }
            return cumulative - allocated
        }
    }
}
