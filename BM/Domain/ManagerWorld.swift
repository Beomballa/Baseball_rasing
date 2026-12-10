import Foundation
import CryptoKit

enum ManagerBattingSide: String, Codable, Equatable {
    case left, right

    var label: String { self == .left ? "좌타" : "우타" }
}

/// Fictional batting sides are fixed once without changing player abilities or match RNG.
struct ManagerBattingSides: Codable, Equatable {
    var version = 1
    let adoptedRevision: Int
    let startCommandID: UUID
    let values: [String: ManagerBattingSide]

    @MainActor static func make(seed: UInt64, players: [ManagerWorldPlayer], adoptedRevision: Int,
                                startCommandID: UUID) -> Self {
        let values = Dictionary(uniqueKeysWithValues: players.map {
            ($0.id.uuidString, generatedSide(seed: seed, id: $0.id))
        })
        return Self(adoptedRevision: adoptedRevision, startCommandID: startCommandID, values: values)
    }

    @MainActor private static func generatedSide(seed: UInt64, id: UUID) -> ManagerBattingSide {
        var value = ManagerWorldGeneration.key("manager-batting-side-v1/\(seed)/\(id.uuidString)")
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        value ^= value >> 31
        return value.isMultiple(of: 2) ? .left : .right
    }

    func subset(for players: [ManagerWorldPlayer]) -> [String: ManagerBattingSide] {
        let ids = Set(players.map { $0.id.uuidString })
        return values.filter { ids.contains($0.key) }
    }

    @MainActor func subset(for players: [ManagerWorldPlayer], in world: ManagerWorld) -> [String: ManagerBattingSide] {
        var result = subset(for: players)
        let imports = Set(world.japaneseImports.map(\.id))
        for player in players where imports.contains(player.id) {
            result[player.id.uuidString] = Self.generatedSide(seed: world.seed, id: player.id)
        }
        return result
    }

    @MainActor func validate(in world: ManagerWorld) throws {
        if let rollover = world.seasonRollover, adoptedRevision < rollover.resultRevision {
            guard self == rollover.openingBattingSides else { throw ManagerWorldError.invalidFile }
            return
        }
        guard version == 1, world.version == 4, adoptedRevision > 0, adoptedRevision <= world.revision,
              values.count == 260, Set(values.keys) == Set(world.domesticStartingPlayers.map { $0.id.uuidString }),
              values == Self.make(seed: world.seed, players: world.domesticStartingPlayers,
                adoptedRevision: adoptedRevision, startCommandID: startCommandID).values,
              let play = world.play,
              let receipt = play.receipts.first(where: { $0.id == startCommandID }),
              case .start(let command) = receipt.command,
              command.expectedRevision >= 0, command.expectedRevision < Int.max,
              command.expectedRevision + 1 == adoptedRevision, receipt.resultRevision == adoptedRevision,
              let match = play.match(fixtureID: command.fixtureID), match.startCommand == command,
              match.startedRevision == adoptedRevision,
              play.matches.filter({ $0.startedRevision < adoptedRevision }).allSatisfy({
                  $0.completedRevision.map { $0 < adoptedRevision } == true
              }) else { throw ManagerWorldError.invalidFile }
    }
}

struct ManagerWorldRules: Codable, Equatable {
    let version: Int
    let teamIDs: [String]
    let gamesPerTeam: Int
    let gapDays: Int
    let pitchersPerTeam: Int
    let battersPerTeam: Int
}

struct ManagerWorldAbilities: Codable, Equatable {
    var contact: Double
    var power: Double
    var discipline: Double
    var speed: Double
    var defense: Double
    var arm: Double
    var mental: Double
    var velocity: Double
    var control: Double
    var stuff: Double
    var breaking: Double
    var stamina: Double

    var values: [Double] {
        [contact, power, discipline, speed, defense, arm, mental, velocity, control, stuff, breaking, stamina]
    }
}

struct ManagerWorldPlayer: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let birthDate: String
    var number: Int
    var teamID: String
    let role: PlayerRole
    let position: String
    var abilities: ManagerWorldAbilities
    var fatigue: Int

    func hasSameIdentity(as other: ManagerWorldPlayer) -> Bool {
        id == other.id && name == other.name && birthDate == other.birthDate
            && number == other.number && role == other.role && position == other.position
    }
}

struct ManagerWorldClub: Codable, Equatable, Identifiable {
    let id: String
    var playerIDs: [UUID]
}

struct ManagerWorldFixture: Codable, Equatable, Identifiable {
    let id: UUID
    let round: Int
    let date: String
    let homeID: String
    let awayID: String

    func includes(_ teamID: String) -> Bool { homeID == teamID || awayID == teamID }
}

/// One aggregate is the atomic boundary. Profile dates remain a legacy initialization input.
struct ManagerWorld: Codable, Equatable, Identifiable {
    var version: Int
    let id: UUID
    let managerID: UUID
    let managerName: String
    let controlledClubID: String
    let leagueID: String
    let startDate: String
    let seasonYear: Int
    let seed: UInt64
    let generationVersion: Int
    let rules: ManagerWorldRules
    var revision: Int
    var gameDate: String
    var clubs: [ManagerWorldClub]
    var players: [ManagerWorldPlayer]
    var fixtures: [ManagerWorldFixture]
    var preparation: ManagerPreparationState? = nil
    var play: ManagerSeasonPlay? = nil
    var training: ManagerTrainingState? = nil
    var battingSides: ManagerBattingSides? = nil
    var coachStaff: ManagerCoachStaff? = nil
    var finances: ManagerClubFinances? = nil
    var market: ManagerTransferMarket? = nil
    var japanMarket: ManagerJapanMarket? = nil
    var jobs: ManagerJobMarket? = nil
    var appointments: [ManagerAppointment]? = nil
    var seasonRollover: ManagerSeasonRollover? = nil

    var seasonStartDate: String { seasonYear == 2026 ? startDate : "\(seasonYear)-04-01" }
    var canOpenNextSeason: Bool {
        guard (2026...2027).contains(seasonYear), let play, play.activeMatch == nil, finances != nil,
              let final = fixtures.last.flatMap({ try? GameDate($0.date) }),
              gameDate == final.adding(days: 1).description else { return false }
        return play.completedFixtureIDs() == Set(fixtures.map(\.id)) && play.matches.count == fixtures.count
    }

    func roster(_ teamID: String, through revision: Int = .max) -> [ManagerWorldPlayer] {
        marketPlayers(players, through: revision, registeredOnly: true).filter { $0.teamID == teamID }
    }

    @MainActor func playableConfirmation(for fixtureID: UUID) -> ManagerConfirmLineupCommand? {
        guard let confirmation = preparation?.confirmations.first(where: { $0.fixtureID == fixtureID }) else { return nil }
        return !hasRegistrationChanges(through: revision) || ManagerLineupRules.issues(confirmation.lineup,in:self).isEmpty ? confirmation : nil
    }
    var controlledFixtures: [ManagerWorldFixture] { fixtures.filter { $0.includes(controlledClubID) } }
    var nextFixture: ManagerWorldFixture? {
        let completed = play?.completedFixtureIDs() ?? []
        return controlledFixtures.first { $0.date >= gameDate && !completed.contains($0.id) }
    }

    @MainActor func validate(for career: ManagerCareer, reusing completedGames: ManagerValidatedCompletedGames? = nil) throws {
        func require(_ condition: Bool) throws { if !condition { throw ManagerWorldError.invalidFile } }
        try require((1...4).contains(version) && generationVersion == 1 && rules.version == 1 && revision >= 0)
        let legacyVersion = (version == 1 && training == nil)
            || (version == 2 && training?.version == 1 && training?.clubAI == nil)
            || (version == 3 && training?.version == 2 && training?.clubAI != nil)
        let sideVersion = version == 4 && battingSides != nil && (training == nil
            || (training?.version == 1 && training?.clubAI == nil)
            || (training?.version == 2 && training?.clubAI != nil))
        try require((legacyVersion && battingSides == nil) || sideVersion)
        try require(managerID == career.id && managerName == career.name)
        var assigned = career.teamID, priorYear = 2026, appointmentIDs = Set<UUID>()
        for appointment in appointments ?? [] {
            let offer = appointment.agreement.offer, opening = appointment.openingCommand
            let agreed = appointment.agreement.command
            guard case let .agree(offerID) = agreed.action, offerID == offer.id else { throw ManagerWorldError.invalidFile }
            try require(appointment.agreement.successful && appointmentIDs.insert(appointment.id).inserted
                && offer.fromClubID == assigned && offer.clubID != assigned && rules.teamIDs.contains(offer.clubID)
                && offer.openingYear > priorYear && offer.openingYear <= seasonYear
                && (7...10).contains(offer.clubRank) && offer.managerRankRequired == min(10, offer.clubRank + 1)
                && offer.id == ManagerWorldGeneration.identity("manager-appointment-v1/\(seed)/\(offer.openingYear - 1)/\(offer.clubID)")
                && appointment.appointmentDate == "\(offer.openingYear)-04-01"
                && agreed.revision >= 0 && agreed.revision < opening.expectedRevision
                && opening.expectedRevision < revision && agreed.date == opening.expectedGameDate)
            assigned = offer.clubID; priorYear = offer.openingYear
        }
        try require(controlledClubID == assigned && (appointments == nil || !appointmentIDs.isEmpty))
        try require(leagueID == career.leagueID && startDate == career.startDate && (2026...2028).contains(seasonYear))
        try require(leagueID == "domestic-first" && rules.teamIDs.contains(controlledClubID))
        let start = try GameDate(seasonStartDate), current = try GameDate(gameDate)
        try require(startDate == ManagerCareerStore.initialDate && current >= start && current.year == seasonYear)
        try require(rules.teamIDs == ManagerCareerStore.teamIDs && rules.gamesPerTeam == 30 && rules.gapDays == 6)
        try require(rules.pitchersPerTeam == 12 && rules.battersPerTeam == 14)
        try require(Set(clubs.map(\.id)) == Set(rules.teamIDs) && clubs.count == 10)
        let domestic = domesticStartingPlayers, imports = japaneseImports
        try require(domestic.count == 260 && players == domestic + imports && Set(players.map(\.id)).count == players.count)
        try require(imports.isEmpty || japanMarket != nil)
        let registeredImports = Set((seasonRollover?.openingRegistration ?? []).map(\.playerID))
            .subtracting(domestic.map(\.id))
        let newImports = (market?.deals ?? []).compactMap { receipt -> UUID? in
            guard let deal = receipt.deal, ManagerJapanMarket.isJapanese(deal.sellerID) else { return nil }
            return deal.playerID
        }
        try require(Set(newImports).count == newImports.count && registeredImports.isDisjoint(with: newImports))
        try require(Set(imports.map(\.id)) == registeredImports.union(newImports))
        try require(Array(imports.suffix(newImports.count)).map(\.id) == newImports)
        for player in imports {
            let original = ManagerJapanMarket.seedPlayer(seed: seed, team: player.teamID, number: player.number)
            try require(original.map { $0.hasSameIdentity(as: player) } == true)
            if training == nil && !registeredImports.contains(player.id) { try require(player == original) }
        }
        for player in players {
            let birthday = try GameDate(player.birthDate)
            try require(!player.name.isEmpty && player.name.count <= 12 && birthday < start)
            try require((1...26).contains(player.number) && (0...100).contains(player.fatigue))
            try require(player.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) })
            try require(player.role == .pitcher ? player.position == "P" : FieldPosition(rawValue: player.position) != nil)
        }
        for club in clubs {
            let roster = players.filter { $0.teamID == club.id }
            try require(roster.count == 26 && roster.filter { $0.role == .pitcher }.count == 12)
            try require(Set(roster.map(\.number)).count == 26 && club.playerIDs.count == 26 && Set(club.playerIDs).count == 26)
            try require(Set(club.playerIDs) == Set(roster.map(\.id)))
            try require(Set(roster.filter { $0.role == .batter }.map(\.position)).isSuperset(of: Set(FieldPosition.allCases.map(\.rawValue))))
        }
        try require(fixtures.count == 150 && Set(fixtures.map(\.id)).count == 150)
        var occupied = Set<String>()
        for fixture in fixtures {
            try require((1...30).contains(fixture.round) && fixture.homeID != fixture.awayID)
            try require(rules.teamIDs.contains(fixture.homeID) && rules.teamIDs.contains(fixture.awayID))
            try require(fixture.date == start.adding(days: (fixture.round - 1) * 6).description)
            try require(occupied.insert(fixture.date + "/" + fixture.homeID).inserted)
            try require(occupied.insert(fixture.date + "/" + fixture.awayID).inserted)
        }
        try require(fixtures.map(\.round) == fixtures.map(\.round).sorted())
        for team in rules.teamIDs {
            let games = fixtures.filter { $0.includes(team) }
            try require(games.count == 30 && games.filter { $0.homeID == team }.count == 15)
            let counts = rules.teamIDs.filter { $0 != team }.map { other in
                games.filter { $0.includes(other) }.count
            }
            try require(counts.filter { $0 == 4 }.count == 3 && counts.filter { $0 == 3 }.count == 6)
            for opponent in rules.teamIDs where opponent != team {
                let pair = games.filter { $0.includes(opponent) }
                try require(abs(pair.filter { $0.homeID == team }.count - pair.filter { $0.awayID == team }.count) <= 1)
            }
        }
        try require((seasonYear == 2026) == (seasonRollover == nil))
        try seasonRollover?.validate(in: self)
        try japanMarket?.validate(in: self)
        try ManagerTransferRules.validate(in: self)
        try battingSides?.validate(in: self)
        try preparation?.validate(in: self)
        try play?.validate(in: self, reusing: completedGames)
        try ManagerJobRules.validate(self)
        try finances?.validate(in: self)
        try coachStaff?.validate(in: self)
        try training?.validate(in: self)
    }
}

enum ManagerWorldError: LocalizedError {
    case invalidFile, unsupportedProfileDate, conflict, missingWorld
    var errorDescription: String? {
        switch self {
        case .invalidFile: "감독 운영 자료를 확인할 수 없습니다. 기존 자료를 보존했습니다."
        case .unsupportedProfileDate: "이미 진행한 감독에게 운영 자료가 없습니다. 과거 경기나 날짜를 새로 만들 수 없습니다."
        case .conflict: "운영 자료가 변경됐습니다. 다시 불러온 뒤 진행해 주세요."
        case .missingWorld: "연결된 감독 운영 자료가 없습니다. 새 세계를 만들지 않았으며 자료 복구가 필요합니다."
        }
    }
}

@MainActor enum ManagerWorldGeneration {
    // A saved seed and generation version are independent of Swift's randomized Hasher.
    static func key(_ text: String) -> UInt64 { MatchNPCFielders.hash(text) }
    static func identity(_ text: String) -> UUID {
        let a = key(text + "/a"), b = key(text + "/b")
        let hex = String(format: "%016llx%016llx", a, b)
        let chars = Array(hex)
        let groups = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(chars[$0]) }
        return UUID(uuidString: groups.joined(separator: "-"))!
    }

    static func make(for career: ManagerCareer) throws -> ManagerWorld {
        guard career.gameDate == career.startDate else { throw ManagerWorldError.unsupportedProfileDate }
        let teams = ManagerCareerStore.teamIDs
        let seed = key("manager-world-v1/" + career.id.uuidString)
        let prefix = "manager-world-v1/\(seed)"
        var players: [ManagerWorldPlayer] = []
        // Initial population only; no rotation or starting lineup is assigned by these slots.
        let positions = ["C", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF", "1B", "2B", "3B", "LF", "RF"]
        for (teamIndex, team) in teams.enumerated() {
            let reference = MatchNPCFielders.make(year: 2026, competition: "domestic-first-team",
                                                homeID: team, awayID: teams[(teamIndex + 1) % teams.count]).home
            for slot in 0..<26 {
                let path = prefix + "/\(team)/\(slot)"
                func stat(_ name: String) -> Double {
                    min(95, max(20, reference.strength + Double(Int(key(path + "/" + name) % 19) - 9)))
                }
                let nameIndex = key(path + "/name")
                let last = NPCIdentity.koreanLast[Int(nameIndex % UInt64(NPCIdentity.koreanLast.count))]
                let first = NPCIdentity.koreanFirst[Int((nameIndex / 31) % UInt64(NPCIdentity.koreanFirst.count))]
                let birthYear = 2026 - 19 - Int(key(path + "/age") % 17)
                players.append(ManagerWorldPlayer(id: identity(path), name: last + first,
                    birthDate: "\(birthYear)-01-01", number: slot + 1, teamID: team,
                    role: slot < 12 ? .pitcher : .batter, position: slot < 12 ? "P" : positions[slot - 12],
                    abilities: ManagerWorldAbilities(contact: stat("contact"), power: stat("power"), discipline: stat("discipline"),
                        speed: stat("speed"), defense: stat("defense"), arm: stat("arm"), mental: stat("mental"),
                        velocity: stat("velocity"), control: stat("control"), stuff: stat("stuff"), breaking: stat("breaking"),
                        stamina: stat("stamina")), fatigue: 0))
            }
        }
        let fixtures = try SeasonSchedule.domesticExpandedFixtures(year: 2026, teamIDs: teams).map {
            ManagerWorldFixture(id: identity(prefix + "/fixture/" + $0.id), round: $0.number,
                                date: $0.date.description, homeID: $0.homeID, awayID: $0.awayID)
        }
        var initialStaff = ManagerCoachStaff.opening(for: career.teamID, withPresets: true)
        initialStaff?.recruitmentOrigin = .newTeamV1
        let result = ManagerWorld(version: 1, id: identity(prefix), managerID: career.id, managerName: career.name,
            controlledClubID: career.teamID, leagueID: career.leagueID, startDate: career.startDate, seasonYear: 2026,
            seed: seed, generationVersion: 1,
            rules: ManagerWorldRules(version: 1, teamIDs: teams, gamesPerTeam: 30, gapDays: 6, pitchersPerTeam: 12, battersPerTeam: 14),
            revision: 0, gameDate: career.gameDate,
            clubs: teams.map { team in ManagerWorldClub(id: team, playerIDs: players.filter { $0.teamID == team }.map(\.id)) },
            players: players, fixtures: fixtures, coachStaff: initialStaff)
        try result.validate(for: career)
        return result
    }
}

struct ManagerSeasonOpeningCommand: Codable, Equatable, Identifiable {
    let id: UUID
    let expectedRevision: Int
    let expectedGameDate: String
}

struct ManagerSeasonOpeningBudget: Codable, Equatable {
    let cashBeforeSettlement: Int
    let closingPayroll: Int
    let carriedCash: Int
    let expectedPayroll: Int
    let assistance: Int
    let account: ManagerClubFunding
    var preseasonPayroll: Int? = nil

    static func make(cash: Int, closingPayroll: Int, expectedPayroll: Int,
                     account: ManagerClubFunding, preseasonPayroll: Int? = nil) -> Self {
        let carried = cash - closingPayroll
        let assistance = max(0, expectedPayroll + account.payrollLimit / 5 - carried)
        return .init(cashBeforeSettlement: cash, closingPayroll: closingPayroll, carriedCash: carried,
            expectedPayroll: expectedPayroll, assistance: assistance,
            account: .init(teamID: account.teamID, openingCash: carried + assistance - (preseasonPayroll ?? 0),
                           payrollLimit: account.payrollLimit, salaries: account.salaries), preseasonPayroll: preseasonPayroll)
    }
}

/// The compressed archive contains the exact last-season save, not a reconstructed report.
struct ManagerSeasonRollover: Codable, Equatable {
    let command: ManagerSeasonOpeningCommand
    let closedYear: Int
    let openingDate: String
    let previousSave: Data
    let compressedDigest: String
    let previousDigest: String
    let budgets: [ManagerSeasonOpeningBudget]
    let openingRegistration: [ManagerTransferRegistration]
    let closedPayrollMonths: [String]
    let openingBattingSides: ManagerBattingSides?
    var openingJapanMarket: ManagerJapanMarket? = nil
    var openingAppointments: [ManagerAppointment]? = nil
    let openingCoachSpending: Int
    let previousTicketRevisions: [Int]
    var carriedContracts: [ManagerCarriedPlayerContract]? = nil
    var preseasonPaidThrough: String? = nil
    var resultRevision: Int { command.expectedRevision + 1 }

    static func preseasonPayroll(for contracts: [ManagerCarriedPlayerContract], team: String) -> Int {
        contracts.filter { $0.terms.buyerID == team }.reduce(0) { $0 + $1.terms.weekly * 13 }
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func archiveBytes() throws -> Data {
        guard Self.digest(previousSave) == compressedDigest else { throw ManagerWorldError.invalidFile }
        let bytes = try (previousSave as NSData).decompressed(using: .lzfse) as Data
        guard Self.digest(bytes) == previousDigest else { throw ManagerWorldError.invalidFile }
        return bytes
    }

    @MainActor func previousWorld(for career: ManagerCareer) throws -> ManagerWorld {
        let old = try JSONDecoder().decode(ManagerWorld.self, from: archiveBytes())
        try old.validate(for: career)
        guard old.canOpenNextSeason, old.seasonYear == closedYear, old.revision == command.expectedRevision,
              old.gameDate == command.expectedGameDate else { throw ManagerWorldError.invalidFile }
        return old
    }

    @MainActor func validate(in world: ManagerWorld) throws {
        guard (2026...2027).contains(closedYear), world.seasonYear == closedYear + 1, openingDate == world.seasonStartDate,
              command.expectedRevision >= 0, command.expectedRevision < Int.max, resultRevision <= world.revision,
              command.expectedGameDate.hasPrefix("\(closedYear)-"), !previousSave.isEmpty,
              Self.digest(previousSave) == compressedDigest, previousDigest.count == 64,
              budgets.map(\.account.teamID) == world.rules.teamIDs, openingCoachSpending >= 0,
              previousTicketRevisions == previousTicketRevisions.sorted(),
              Set(previousTicketRevisions).count == previousTicketRevisions.count,
              previousTicketRevisions.allSatisfy({ $0 > 0 && $0 < resultRevision }),
              closedPayrollMonths == Array(Set(closedPayrollMonths)).sorted(),
              closedPayrollMonths.allSatisfy({ $0.hasPrefix("\(closedYear)-") && $0 >= command.expectedGameDate }),
              Set(openingRegistration.map(\.playerID)).count == openingRegistration.count,
              openingRegistration.allSatisfy({ entry in
                  world.players.contains(where: { $0.id == entry.playerID }) &&
                      world.rules.teamIDs.contains(entry.teamID) && (1...26).contains(entry.number)
              }),
              let finance = world.finances, finance.accounts == budgets.map(\.account),
              finance.adoptedRevision == resultRevision, finance.startsOn == openingDate,
              openingJapanMarket.map({ $0 == world.japanMarket }) ?? true,
              openingAppointments == world.appointments else {
            throw ManagerWorldError.invalidFile
        }
        let roster = world.marketPlayers(world.players, through: resultRevision)
        let newSeason = closedYear == 2027
        guard newSeason ? (preseasonPaidThrough == "2028-03-31" && carriedContracts != nil)
                        : (preseasonPaidThrough == nil && carriedContracts == nil) else { throw ManagerWorldError.invalidFile }
        let contracts = carriedContracts ?? []
        let appointment = openingAppointments?.last.flatMap { $0.agreement.offer.openingYear == world.seasonYear ? $0 : nil }
        guard appointment.map({ $0.openingCommand == command && $0.appointmentDate == openingDate }) ?? true else {
            throw ManagerWorldError.invalidFile
        }
        let formerClub = appointment?.agreement.offer.fromClubID ?? world.controlledClubID
        guard Set(contracts.map(\.dealID)).count == contracts.count,
              Set(contracts.map(\.terms.playerID)).count == contracts.count,
              contracts.allSatisfy({ contract in
                let terms = contract.terms
                return terms.guaranteeThroughYear == 2028 && terms.buyerID == formerClub &&
                    terms.sellerID != terms.buyerID && world.rules.teamIDs.contains(terms.sellerID) &&
                    (1...ManagerTransferRules.maxWeekly).contains(terms.weekly) &&
                    roster.contains { $0.id == terms.playerID && $0.teamID == terms.buyerID &&
                        ManagerTransferRole.choices(for: $0).contains(terms.role) }
              }) else { throw ManagerWorldError.invalidFile }
        let established = ManagerClubFinanceRules.openingBudgets(count: budgets.count)
        for (index, item) in budgets.enumerated() {
            let a = item.account
            let owners = roster.filter { $0.teamID == a.teamID }.map(\.id)
            let fixed = contracts.filter { $0.terms.buyerID == a.teamID }
            let accounted = a.salaries.map(\.playerID) + fixed.map(\.terms.playerID)
            let safeCash = (Int.min / 4)...(Int.max / 4)
            guard Set(owners) == Set(accounted), owners.count == accounted.count,
                  safeCash.contains(item.cashBeforeSettlement), safeCash.contains(item.closingPayroll),
                  a.payrollLimit == established[index].payroll, a.salaries.allSatisfy({ $0.annualWon > 0 && $0.annualWon <= a.payrollLimit }),
                  (fixed.isEmpty ? a.salaries.reduce(0, { $0 + $1.annualWon }) == a.payrollLimit
                                 : a.salaries.reduce(0, { $0 + $1.annualWon }) < a.payrollLimit),
                  ManagerTransferRules.legal(world.roster(a.teamID, through: resultRevision)),
                  item.closingPayroll >= 0,
                  item.preseasonPayroll == (newSeason ? Self.preseasonPayroll(for: fixed, team: a.teamID) : nil),
                  item.expectedPayroll == (try finance.committed(for: a)) + (try fixed.reduce(0) {
                    try $0 + ManagerTransferRules.weeklyCommitment($1.terms.weekly, from: "2028-01-01", seasonYear: 2028)
                  }),
                  item == ManagerSeasonOpeningBudget.make(cash: item.cashBeforeSettlement, closingPayroll: item.closingPayroll,
                                             expectedPayroll: item.expectedPayroll, account: a,
                                             preseasonPayroll: item.preseasonPayroll) else {
                throw ManagerWorldError.invalidFile
            }
        }
    }

    @MainActor static func open(_ command: ManagerSeasonOpeningCommand, from old: ManagerWorld,
                                previousBytes: Data) throws -> ManagerWorld {
        guard old.canOpenNextSeason, old.revision == command.expectedRevision, old.gameDate == command.expectedGameDate,
              old.revision < Int.max, let previousFinance = old.finances else {
            throw ManagerWorldError.conflict
        }
        let year = old.seasonYear + 1
        let opening = "\(year)-04-01"
        let revision = old.revision + 1
        let fixtures = try SeasonSchedule.domesticExpandedFixtures(year: year, teamIDs: old.rules.teamIDs).map {
            ManagerWorldFixture(id: ManagerWorldGeneration.identity("manager-world-v1/\(old.seed)/fixture/" + $0.id),
                round: $0.number, date: $0.date.description, homeID: $0.homeID, awayID: $0.awayID)
        }
        let base = ManagerClubFinances(startsOn: opening, adoptedRevision: revision, accounts: [])
        let contracts = year == 2028 ? ManagerTransferRules.carryContracts(in: old) : []
        let budgets = try previousFinance.accounts.map { prior in
            let fixed = contracts.filter { $0.terms.buyerID == prior.teamID }
            // Legacy post-round saves never acquire backdated authority to send offers. They can still open the next season.
            let limit = ManagerTransferRules.futureLimit(in: old, team: prior.teamID) ?? prior.payrollLimit
            let salaryTable = ManagerTransferRules.openingBaseSalaries(roster: old.ownedRoster(prior.teamID), limit: limit, contracts: fixed)
            let account = ManagerClubFunding(teamID: prior.teamID, openingCash: 0, payrollLimit: limit, salaries: salaryTable)
            let balance = try ManagerTransferRules.balance(in: old, team: prior.teamID)
            let guarantee = try fixed.reduce(0) { try $0 + ManagerTransferRules.weeklyCommitment($1.terms.weekly,
                from: "2028-01-01", seasonYear: 2028) }
            return ManagerSeasonOpeningBudget.make(cash: balance.cash, closingPayroll: balance.remaining,
                                 expectedPayroll: try base.committed(for: account) + guarantee, account: account,
                                 preseasonPayroll: year == 2028 ? Self.preseasonPayroll(for: fixed, team: prior.teamID) : nil)
        }
        let paid = Set(previousFinance.payroll.map(\.paidThrough))
        let months = try ManagerClubFinanceRules.paymentDates(starting: previousFinance.startsOn)
            .map(\.description).filter { !paid.contains($0) }
        let agreement = old.jobs?.agreement
        let nextOwner = agreement?.offer.clubID ?? old.controlledClubID
        var targetSeason: ManagerWorld? = old
        var history = old.appointments
        if let agreement {
            guard ManagerJobRules.opportunities(in: old).contains(agreement.offer),
                  agreement.offer.openingYear == year, command.id != agreement.id else { throw ManagerJobError.stale }
            history = (history ?? []) + [.init(agreement: agreement, appointmentDate: opening, openingCommand: command)]

            // Coaches and the club's saved plans belong to that club, not the departing manager.
            var previous = old.seasonRollover
            targetSeason = nil
            while let archive = previous {
                let captured = try JSONDecoder().decode(ManagerWorld.self, from: archive.archiveBytes())
                guard captured.id == old.id, captured.managerID == old.managerID,
                      captured.seasonYear == archive.closedYear else { throw ManagerWorldError.invalidFile }
                if captured.controlledClubID == nextOwner { targetSeason = captured; break }
                previous = captured.seasonRollover
            }
        }
        let earlier = (targetSeason?.seasonRollover?.previousTicketRevisions ?? [])
            + (targetSeason?.play?.matches.compactMap { $0.game.fixture.includes(nextOwner) ? $0.completedRevision : nil }.sorted() ?? [])
        let coachSpend = (targetSeason?.seasonRollover?.openingCoachSpending ?? 0)
            + (targetSeason.map { ManagerCoachUpgradeRules.spent(in: $0) } ?? 0)
        var registrations = Dictionary(uniqueKeysWithValues: (old.seasonRollover?.openingRegistration ?? []).map { ($0.playerID, $0) })
        registrations.merge(old.market?.rosterChanges() ?? [:]) { _, latest in latest }
        let archive = try (previousBytes as NSData).compressed(using: .lzfse) as Data
        let carryJapan: ManagerJapanMarket?
        if old.japanMarket != nil {
            let cash = try Dictionary(uniqueKeysWithValues: ManagerJapanMarket.teamIDs.map { team in
                let balance = try ManagerTransferRules.balance(in: old, team: team)
                // Preserve game-currency cash and cover only the shortfall in the new operating floor.
                let payroll = ManagerJapanMarket.roster(team, in: old).reduce(0) {
                    $0 + ManagerJapanMarket.salary(for: $1)
                }
                return (team, max(balance.available, payroll + ManagerJapanMarket.payrollLimit / 5))
            })
            carryJapan = ManagerJapanMarket.make(year: year, cash: cash)
        } else {
            carryJapan = nil
        }
        let rollover = Self(command: command, closedYear: old.seasonYear, openingDate: opening,
            previousSave: archive, compressedDigest: digest(archive), previousDigest: digest(previousBytes), budgets: budgets,
            openingRegistration: registrations.values.sorted { $0.playerID.uuidString < $1.playerID.uuidString },
            closedPayrollMonths: months, openingBattingSides: old.battingSides, openingJapanMarket: carryJapan,
            openingAppointments: history, openingCoachSpending: coachSpend,
            previousTicketRevisions: earlier, carriedContracts: year == 2028 ? contracts : nil,
            preseasonPaidThrough: year == 2028 ? "2028-03-31" : nil)
        var preparation = targetSeason?.preparation
        preparation?.confirmations = []
        let teamTactics = preparation?.tacticsSetups?.filter { $0.fixtureID == nil }
        preparation?.tacticsSetups = teamTactics
        if let defaults = preparation?.defaults, !ManagerLineupRules.issues(defaults.lineup, roster: old.roster(nextOwner)).isEmpty {
            preparation?.defaults = nil
        }
        return ManagerWorld(version: old.battingSides == nil ? 1 : 4, id: old.id, managerID: old.managerID,
            managerName: old.managerName, controlledClubID: nextOwner, leagueID: old.leagueID, startDate: old.startDate,
            seasonYear: year, seed: old.seed, generationVersion: old.generationVersion, rules: old.rules,
            revision: revision, gameDate: opening, clubs: old.clubs, players: old.players, fixtures: fixtures,
            preparation: preparation, battingSides: old.battingSides, coachStaff: targetSeason?.coachStaff,
            finances: ManagerClubFinances(startsOn: opening, adoptedRevision: revision, accounts: budgets.map(\.account)),
            japanMarket: carryJapan, appointments: history, seasonRollover: rollover)
    }
}
